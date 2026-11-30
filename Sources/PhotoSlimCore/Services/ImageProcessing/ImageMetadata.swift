import Foundation
import ImageIO
import CoreLocation

/// 撮影日時・位置の指定(PHAsset側が優先)。
public struct MetadataOverrides: Sendable {
    public var creationDate: Date?
    public var location: CLLocationCoordinate2D?
    public var altitude: Double?
    public init(creationDate: Date? = nil, location: CLLocationCoordinate2D? = nil, altitude: Double? = nil) {
        self.creationDate = creationDate; self.location = location; self.altitude = altitude
    }
}

extension CLLocationCoordinate2D: @unchecked @retroactive Sendable {}

public struct ImageMetadataSnapshot: Sendable, Equatable {
    public var exifDate: Date?
    public var timeZoneOffset: String?      // OffsetTimeOriginal 例 "+09:00"(元にある場合のみ)
    public var altitude: Double?
    public var cameraKeys: Set<String> = [] // 存在するカメラ・レンズ・露出情報のキー
    public var latitude: Double?
    public var longitude: Double?
    public var orientation: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var hasGPS: Bool { latitude != nil && longitude != nil }
}

public enum ImageMetadata {
    static let exifDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.timeZone = .current
        return f
    }()
    static let offsetFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "xxx"; f.timeZone = .current; return f
    }()
    static let gpsDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd"; f.timeZone = TimeZone(identifier: "UTC"); return f
    }()
    static let gpsTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"; f.timeZone = TimeZone(identifier: "UTC"); return f
    }()

    /// "+09:00" → TimeZone。元のオフセットを使い、無ければ nil(新規付与しない)。
    static func timeZone(fromOffset s: String?) -> TimeZone? {
        guard let s, s.count == 6, let sign = s.first, sign == "+" || sign == "-",
              let h = Int(s.dropFirst().prefix(2)), let m = Int(s.suffix(2)) else { return nil }
        return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (h * 3600 + m * 60))
    }

    static func parseExifDate(_ str: String, tz: TimeZone) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"; f.timeZone = tz
        return f.date(from: str)
    }
    static func formatExifDate(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"; f.timeZone = tz
        return f.string(from: d)
    }

    /// カメラ・レンズ・露出(ISO/シャッター/絞り)情報のうち、存在するキー名。
    public static func cameraKeys(in props: [CFString: Any]) -> Set<String> {
        var out = Set<String>()
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if tiff[kCGImagePropertyTIFFMake] != nil { out.insert("make") }
        if tiff[kCGImagePropertyTIFFModel] != nil { out.insert("model") }
        if exif[kCGImagePropertyExifLensModel] != nil { out.insert("lens") }
        if exif[kCGImagePropertyExifISOSpeedRatings] != nil { out.insert("iso") }
        if exif[kCGImagePropertyExifExposureTime] != nil { out.insert("shutter") }
        if exif[kCGImagePropertyExifFNumber] != nil { out.insert("aperture") }
        if exif[kCGImagePropertyExifFocalLength] != nil { out.insert("focal") }
        return out
    }

    /// 保持を許可するEXIFキー(許可リスト)。MakerNote等は無条件コピーしない。
    static let exifAllow: [CFString] = [
        kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifExposureProgram,
        kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifVersion,
        kCGImagePropertyExifShutterSpeedValue, kCGImagePropertyExifApertureValue,
        kCGImagePropertyExifBrightnessValue, kCGImagePropertyExifExposureBiasValue,
        kCGImagePropertyExifMeteringMode, kCGImagePropertyExifFlash, kCGImagePropertyExifFocalLength,
        kCGImagePropertyExifFocalLenIn35mmFilm, kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel,
        kCGImagePropertyExifLensSpecification, kCGImagePropertyExifWhiteBalance,
        kCGImagePropertyExifSceneCaptureType, kCGImagePropertyExifSubjectArea,
        kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized,
        kCGImagePropertyExifExposureMode, kCGImagePropertyExifSensingMethod,
    ]
    static let tiffAllow: [CFString] = [
        kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware,
    ]
    static let dateEpsilon: TimeInterval = 1.0
    static let gpsKeys: [CFString] = [
        kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, kCGImagePropertyGPSLongitude,
        kCGImagePropertyGPSLongitudeRef, kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef,
        kCGImagePropertyGPSTimeStamp, kCGImagePropertyGPSDateStamp, kCGImagePropertyGPSSpeed,
        kCGImagePropertyGPSSpeedRef, kCGImagePropertyGPSImgDirection, kCGImagePropertyGPSImgDirectionRef,
    ]

    /// 出力用メタデータ辞書を構築。向きは実画素へ適用済みのため1に固定。
    public static func buildOutputProperties(source: [CFString: Any], keepDate: Bool, keepLocation: Bool,
                                             overrides: MetadataOverrides, width: Int, height: Int) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        out[kCGImagePropertyOrientation] = 1
        out[kCGImagePropertyPixelWidth] = width
        out[kCGImagePropertyPixelHeight] = height

        // EXIF
        var exif: [CFString: Any] = [:]
        let srcExif = source[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for k in exifAllow { if let v = srcExif[k] { exif[k] = v } }
        exif[kCGImagePropertyExifPixelXDimension] = width
        exif[kCGImagePropertyExifPixelYDimension] = height

        // TIFF (Orientationは含めない)
        var tiff: [CFString: Any] = [:]
        let srcTiff = source[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        for k in tiffAllow { if let v = srcTiff[k] { tiff[k] = v } }

        if keepDate {
            // タイムゾーンは元ファイルのオフセットのみ引き継ぎ、無い場合は新規付与しない。
            let srcOffset = srcExif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            let tz = timeZone(fromOffset: srcOffset) ?? .current
            let srcStr = srcExif[kCGImagePropertyExifDateTimeOriginal] as? String
            let srcDate = srcStr.flatMap { parseExifDate($0, tz: tz) }
            if let d = overrides.creationDate ?? srcDate {
                // 同じ時刻なら元の文字列をそのまま保持。PHAsset側で日時が変更されていれば PHAsset を優先。
                let s = (srcStr != nil && srcDate != nil && abs(srcDate!.timeIntervalSince(d)) <= dateEpsilon) ? srcStr! : formatExifDate(d, tz: tz)
                exif[kCGImagePropertyExifDateTimeOriginal] = s
                exif[kCGImagePropertyExifDateTimeDigitized] = (srcExif[kCGImagePropertyExifDateTimeDigitized] as? String) ?? s
                tiff[kCGImagePropertyTIFFDateTime] = (srcTiff[kCGImagePropertyTIFFDateTime] as? String) ?? s
                if let off = srcOffset {
                    exif[kCGImagePropertyExifOffsetTimeOriginal] = off
                    exif[kCGImagePropertyExifOffsetTimeDigitized] = (srcExif[kCGImagePropertyExifOffsetTimeDigitized] as? String) ?? off
                    if let o = srcExif[kCGImagePropertyExifOffsetTime] as? String { exif[kCGImagePropertyExifOffsetTime] = o }
                }
            }
        }
        if !exif.isEmpty { out[kCGImagePropertyExifDictionary] = exif }
        if !tiff.isEmpty { out[kCGImagePropertyTIFFDictionary] = tiff }

        // GPS: PHAsset側(overrides)優先。無い場合は元EXIFを引き継ぐのみで、推定しない。
        if keepLocation {
            let srcGPS = (source[kCGImagePropertyGPSDictionary] as? [CFString: Any]) ?? [:]
            var allowed: [CFString: Any] = [:]
            for k in gpsKeys { if let v = srcGPS[k] { allowed[k] = v } }
            if let c = overrides.location {
                // 元ファイルの座標がPHAssetと一致するときだけ標高・速度・方位も引き継ぐ(別地点の値を混ぜない)
                var gps: [CFString: Any] = [:]
                if let la = srcGPS[kCGImagePropertyGPSLatitude] as? Double, let lo = srcGPS[kCGImagePropertyGPSLongitude] as? Double,
                   MetadataCompare.sameLocation(
                    srcGPS[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -la : la,
                    srcGPS[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -lo : lo, c.latitude, c.longitude) {
                    gps = allowed
                }
                gps[kCGImagePropertyGPSLatitude] = abs(c.latitude)
                gps[kCGImagePropertyGPSLatitudeRef] = c.latitude >= 0 ? "N" : "S"
                gps[kCGImagePropertyGPSLongitude] = abs(c.longitude)
                gps[kCGImagePropertyGPSLongitudeRef] = c.longitude >= 0 ? "E" : "W"
                if let alt = overrides.altitude {
                    gps[kCGImagePropertyGPSAltitude] = abs(alt)
                    gps[kCGImagePropertyGPSAltitudeRef] = alt < 0 ? 1 : 0
                }
                if gps[kCGImagePropertyGPSDateStamp] == nil, let d = overrides.creationDate {
                    gps[kCGImagePropertyGPSDateStamp] = gpsDateFormatter.string(from: d)
                    gps[kCGImagePropertyGPSTimeStamp] = gpsTimeFormatter.string(from: d)
                }
                out[kCGImagePropertyGPSDictionary] = gps
            } else if !allowed.isEmpty {
                out[kCGImagePropertyGPSDictionary] = allowed
            }
        }
        // IPTC/XMP: 位置・日時保持OFFのときに漏れないよう、現状は許可リスト外として引き継がない。
        return out
    }

    /// ファイルからメタデータを読み取る(検証用)。日時は元のオフセットがあればそれで解釈する。
    public static func read(url: URL) -> ImageMetadataSnapshot? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
        var date: Date?
        if let s = exif?[kCGImagePropertyExifDateTimeOriginal] as? String {
            date = parseExifDate(s, tz: timeZone(fromOffset: offset) ?? .current)
        }
        var lat: Double?, lon: Double?, alt: Double?
        if let gps, let la = gps[kCGImagePropertyGPSLatitude] as? Double, let lo = gps[kCGImagePropertyGPSLongitude] as? Double {
            lat = (gps[kCGImagePropertyGPSLatitudeRef] as? String == "S") ? -la : la
            lon = (gps[kCGImagePropertyGPSLongitudeRef] as? String == "W") ? -lo : lo
            if let a = gps[kCGImagePropertyGPSAltitude] as? Double {
                alt = (gps[kCGImagePropertyGPSAltitudeRef] as? Int == 1) ? -a : a
            }
        }
        return ImageMetadataSnapshot(
            exifDate: date, timeZoneOffset: offset, altitude: alt, cameraKeys: cameraKeys(in: p),
            latitude: lat, longitude: lon,
            orientation: (p[kCGImagePropertyOrientation] as? Int) ?? 1,
            pixelWidth: (p[kCGImagePropertyPixelWidth] as? Int) ?? 0,
            pixelHeight: (p[kCGImagePropertyPixelHeight] as? Int) ?? 0)
    }

    /// 元ファイルと出力ファイルのファイル内メタデータを比較し、保持状況を作る。
    /// 元に無い情報は notPresent(新規付与していないことも確認)。
    public static func fileLevelPreservation(source: ImageMetadataSnapshot?, output: ImageMetadataSnapshot?,
                                             keepDate: Bool, keepLocation: Bool,
                                             overrides: MetadataOverrides, into r: inout PreservationReport) {
        guard let output else { return }
        let srcDate = overrides.creationDate ?? source?.exifDate
        if !keepDate { r.fileDate = output.exifDate == nil ? .removedByUser : .lost }
        else if srcDate == nil { r.fileDate = output.exifDate == nil ? .notPresent : .lost }   // 付与してはいけない
        else { r.fileDate = MetadataCompare.sameDate(output.exifDate, srcDate) ? .kept : .lost }

        if keepDate {
            if source?.timeZoneOffset == nil { r.timeZone = output.timeZoneOffset == nil ? .notPresent : .lost }
            else { r.timeZone = output.timeZoneOffset == source?.timeZoneOffset ? .kept : .lost }
        } else { r.timeZone = output.timeZoneOffset == nil ? .removedByUser : .lost }

        let srcHasLoc = overrides.location != nil || source?.hasGPS == true
        if !keepLocation {
            r.fileLocation = output.hasGPS ? .lost : .removedByUser
            r.altitude = output.altitude == nil ? .removedByUser : .lost
        } else if !srcHasLoc {
            r.fileLocation = output.hasGPS ? .lost : .notPresent
            r.altitude = output.altitude == nil ? .notPresent : .lost
        } else {
            let la = overrides.location?.latitude ?? source?.latitude, lo = overrides.location?.longitude ?? source?.longitude
            r.fileLocation = MetadataCompare.sameLocation(output.latitude, output.longitude, la, lo) ? .kept : .lost
            let srcAlt = overrides.altitude ?? source?.altitude
            r.altitude = srcAlt == nil ? (output.altitude == nil ? .notPresent : .lost) : (output.altitude != nil ? .kept : .lost)
        }

        let want = source?.cameraKeys ?? []
        r.cameraInfo = want.isEmpty ? .notPresent : (want.isSubset(of: output.cameraKeys) ? .kept : .lost)
    }
}
