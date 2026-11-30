import Foundation
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

/// 比較画面用に、実ファイルから読み取った情報。
public struct MediaFileInfo: Sendable, Equatable {
    public var kind: MediaKind
    public var formatName: String        // JPEG / HEIC / MP4 / MOV …
    public var bytes: Int64
    public var width: Int                // 表示向きでの寸法
    public var height: Int
    public var duration: TimeInterval?
    public var frameRate: Double?
    public var codec: String?            // H.264 / HEVC …
    public var hasHDR: Bool              // 写真: HDRゲインマップ / 動画: HDRトラック
    public var hasAudio: Bool?
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?

    public var hasLocation: Bool { latitude != nil && longitude != nil }
    public var pixelsText: String { "\(width) × \(height)" }

    public static func read(url: URL, kind: MediaKind) async -> MediaFileInfo? {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        switch kind {
        case .photo: return readPhoto(url, bytes: bytes)
        case .video: return await readVideo(url, bytes: bytes)
        }
    }

    static func readPhoto(_ url: URL, bytes: Int64) -> MediaFileInfo? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let o = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let swap = (5...8).contains(o)      // 90度系の向きは表示上の縦横が入れ替わる
        let type = (CGImageSourceGetType(src) as String?).flatMap { UTType($0) }
        let name: String = type.map { $0.conforms(to: .heic) ? "HEIC" : ($0.conforms(to: .jpeg) ? "JPEG" : ($0.conforms(to: .png) ? "PNG" : ($0.preferredFilenameExtension ?? "?").uppercased())) } ?? "?"
        let (_, aux) = ImageIOCompressor.inspect(src)
        let md = ImageMetadata.read(url: url)
        return MediaFileInfo(kind: .photo, formatName: name, bytes: bytes, width: swap ? h : w, height: swap ? w : h,
                             duration: nil, frameRate: nil, codec: nil, hasHDR: aux.contains("hdrGainMap"), hasAudio: nil,
                             creationDate: md?.exifDate, latitude: md?.latitude, longitude: md?.longitude, altitude: md?.altitude)
    }

    static func readVideo(_ url: URL, bytes: Int64) async -> MediaFileInfo? {
        let asset = AVURLAsset(url: url)
        guard let v = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, t, fps) = try? await v.load(.naturalSize, .preferredTransform, .nominalFrameRate),
              let dur = try? await asset.load(.duration) else { return nil }
        let d = size.applying(t)
        var codec: String?
        if let fd = try? await v.load(.formatDescriptions).first {
            switch CMFormatDescriptionGetMediaSubType(fd) {
            case kCMVideoCodecType_H264: codec = "H.264"
            case kCMVideoCodecType_HEVC: codec = "HEVC"
            case let other: codec = fourCC(other)
            }
        }
        let chars = (try? await v.load(.mediaCharacteristics)) ?? []
        let audio = ((try? await asset.loadTracks(withMediaType: .audio))?.count ?? 0) > 0
        let ext = url.pathExtension.lowercased()
        let m = await VideoMetadataReader.read(url: url)
        return MediaFileInfo(kind: .video, formatName: ext == "mov" ? "MOV" : (ext == "mp4" ? "MP4" : ext.uppercased()), bytes: bytes,
                             width: Int(abs(d.width).rounded()), height: Int(abs(d.height).rounded()),
                             duration: dur.seconds.isFinite ? dur.seconds : nil, frameRate: Double(fps), codec: codec,
                             hasHDR: chars.contains(.containsHDRVideo), hasAudio: audio,
                             creationDate: m.date, latitude: m.latitude, longitude: m.longitude, altitude: nil)
    }

    static func fourCC(_ v: FourCharCode) -> String {
        let b = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(bytes: b, encoding: .ascii) ?? "?"
    }
}

public enum HDRChange: String, Sendable, Equatable {
    case none          // 元もSDR
    case droppedToSDR  // 元はHDR → SDR出力でHDR情報が失われた
    case kept          // HDRのまま
}

/// 圧縮前後の比較結果(純粋関数で構築)。
public struct ComparisonReport: Sendable, Equatable {
    public var original: MediaFileInfo
    public var processed: MediaFileInfo
    public var reductionPercent: Double?    // 容量削減率(増加時は負)
    public var date: Preservation
    public var location: Preservation
    public var hdr: HDRChange
    public var dimensionsChanged: Bool
    public var fpsChanged: Bool
    public var durationDelta: TimeInterval?

    public static func make(original o: MediaFileInfo, processed p: MediaFileInfo, keepDate: Bool, keepLocation: Bool) -> ComparisonReport {
        func pres(keep: Bool, src: Bool, out: Bool, same: Bool) -> Preservation {
            if !keep { return out ? .lost : .removedByUser }
            if !src { return out ? .lost : .notPresent }   // 元に無い情報を付与していないか
            return (out && same) ? .kept : .lost
        }
        return ComparisonReport(
            original: o, processed: p,
            reductionPercent: o.bytes > 0 ? (1 - Double(p.bytes) / Double(o.bytes)) * 100 : nil,
            date: pres(keep: keepDate, src: o.creationDate != nil, out: p.creationDate != nil,
                       same: MetadataCompare.sameDate(o.creationDate, p.creationDate)),
            location: pres(keep: keepLocation, src: o.hasLocation, out: p.hasLocation,
                           same: MetadataCompare.sameLocation(o.latitude, o.longitude, p.latitude, p.longitude)),
            hdr: o.hasHDR ? (p.hasHDR ? .kept : .droppedToSDR) : .none,
            dimensionsChanged: o.width != p.width || o.height != p.height,
            fpsChanged: (o.frameRate ?? 0) > 0 && abs((o.frameRate ?? 0) - (p.frameRate ?? 0)) > 0.5,
            durationDelta: (o.duration != nil && p.duration != nil) ? p.duration! - o.duration! : nil)
    }
}
