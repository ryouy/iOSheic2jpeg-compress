import Testing
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import CoreLocation
@testable import PhotoSlimCore

/// 画像を共通のsRGB 8bitに描画して画素を取り出す(色・クリップの比較用)。
func rgbaPixels(_ img: CGImage, size: Int = 64) -> [UInt8] {
    var buf = [UInt8](repeating: 0, count: size * size * 4)
    let ctx = CGContext(data: &buf, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
    return buf
}

func loadImage(_ url: URL) -> CGImage? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

@Suite("写真: モード・HDR→SDR・メタデータ")
struct PhotoFeatureTests {
    // MARK: ポリシー(モード)

    func asset(_ f: PhotoFormat) -> MediaAsset { MediaAsset(localIdentifier: "a", kind: .photo, photoFormat: f) }

    @Test func policyReductionComputesPerFileTarget() {
        var s = PhotoSettings(mode: .reduction, outputFormat: .keepOriginal); s.reductionPercent = 75
        #expect(PhotoPolicy.targetBytes(settings: s, originalBytes: 4_000_000) == 1_000_000)
        #expect(PhotoPolicy.decide(asset: asset(.jpeg), originalBytes: 4_000_000, settings: s) == .process(.jpeg, forced: false))
        s.reductionPercent = 0; #expect(PhotoPolicy.targetBytes(settings: s, originalBytes: 1) == nil)
    }
    @Test func policyConvertOnlySameFormatIsSkipped() {
        let s = PhotoSettings(mode: .convertOnly, outputFormat: .jpeg)
        #expect(PhotoPolicy.decide(asset: asset(.jpeg), originalBytes: 9_000_000, settings: s) == .skipNoConversion)
        #expect(PhotoPolicy.decide(asset: asset(.heic), originalBytes: 9_000_000, settings: s) == .process(.jpeg, forced: true))
    }
    @Test func policyAutoQualityNeverSkipsBySize() {
        let s = PhotoSettings(mode: .autoQuality, outputFormat: .keepOriginal, targetBytes: 10_000_000)
        #expect(PhotoPolicy.decide(asset: asset(.jpeg), originalBytes: 100, settings: s) == .process(.jpeg, forced: false))
    }

    // MARK: エンコーダの各モード

    @Test func reductionAndAutoModesEncode() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg")
        try TestSupport.makeJPEG(at: src, width: 2400, height: 1600)
        let orig = TestSupport.fileSize(src)

        var red = PhotoSettings(mode: .reduction, outputFormat: .keepOriginal); red.targetBytes = orig / 2
        let o1 = dir.appendingPathComponent("o1.jpg")
        guard case .encoded(let r1) = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: o1, outputType: .jpeg, settings: red)) else { Issue.record("unreachable"); return }
        #expect(r1.bytes <= orig / 2)

        let auto = PhotoSettings(mode: .autoQuality, outputFormat: .keepOriginal)
        let o2 = dir.appendingPathComponent("o2.jpg")
        guard case .encoded(let r2) = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: o2, outputType: .jpeg, settings: auto)) else { Issue.record("unreachable"); return }
        #expect(r2.trialCount == 1 && r2.quality == auto.autoQualityJPEG)         // 容量探索はせず画質優先
        #expect(r2.width == 2400 && r2.height == 1600)                            // 解像度は維持
    }

    // MARK: SDR出力の色・階調(白飛び・黒つぶれ・色変化)

    @Test func sdrOutputKeepsTonalRangeAndColorSpace() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 1024, height: 512, displayP3: true, flat: true)   // 黒→白のグラデーション(Display P3)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                                              settings: PhotoSettings(mode: .autoQuality, outputFormat: .keepOriginal, autoQualityJPEG: 0.9)))
        let a = try #require(loadImage(src)), b = try #require(loadImage(out))
        // 色空間が変わっていない(色の変化を避ける)
        #expect(a.colorSpace?.name as String? == b.colorSpace?.name as String?)
        let pa = rgbaPixels(a), pb = rgbaPixels(b)
        var sum = 0, maxDiff = 0, n = 0
        for i in stride(from: 0, to: pa.count, by: 4) { for c in 0..<3 { let d = abs(Int(pa[i + c]) - Int(pb[i + c])); sum += d; maxDiff = max(maxDiff, d); n += 1 } }
        #expect(Double(sum) / Double(n) < 2.0, "mean diff \(Double(sum) / Double(n))")     // 平均誤差は微小
        #expect(maxDiff <= 12)
        // 黒つぶれ・白飛びがない: 最暗/最明が維持される
        let minA = pa.enumerated().filter { $0.offset % 4 < 3 }.map(\.element).min()!, maxA = pa.enumerated().filter { $0.offset % 4 < 3 }.map(\.element).max()!
        let minB = pb.enumerated().filter { $0.offset % 4 < 3 }.map(\.element).min()!, maxB = pb.enumerated().filter { $0.offset % 4 < 3 }.map(\.element).max()!
        #expect(abs(Int(minA) - Int(minB)) <= 4 && abs(Int(maxA) - Int(maxB)) <= 4, "range \(minA)-\(maxA) → \(minB)-\(maxB)")
        // 中間調のランプが単調(階調のつぶれ/反転なし)
        let row = (0..<64).map { Int(pb[((32 * 64) + $0) * 4]) }
        #expect(zip(row, row.dropFirst()).allSatisfy { $0 <= $1 + 3 })
    }

    @Test func hdrColorSpaceIsConvertedNotClipped() throws {
        // PQ(ITU-R 2100)色空間の画像はSDR(Display P3)へ明示変換される。SDR画像は触らない。
        let sdr = try #require(loadImageFromGradient(space: CGColorSpace(name: CGColorSpace.displayP3)!))
        #expect(!SDRColor.needsConversion(sdr))
        if let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ) {
            let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 16, bytesPerRow: 0, space: pq,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            if let img = ctx?.makeImage() {
                #expect(SDRColor.needsConversion(img))
                let out = try SDRColor.ensureSDR(img)
                #expect(out.bitsPerComponent == 8 && !SDRColor.needsConversion(out))
            }
        }
    }
    func loadImageFromGradient(space: CGColorSpace) -> CGImage? {
        CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
    }

    @Test func gainMapPhotoIsDroppedToSDROrExcludedBySetting() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("hdr.heic")
        guard try Self.makeGainMapHEIC(at: src) else {
            // HEICゲインマップを合成できない環境(要・実機の実HDR写真での確認)
            Issue.record("ゲインマップ付きHEICをこの環境で合成できなかったため、HDR→SDR変換は実機の実写真で要確認"); return
        }
        let s0 = CGImageSourceCreateWithURL(src as CFURL, nil)!
        #expect(ImageIOCompressor.inspect(s0).auxiliary.contains("hdrGainMap"))
        // 既定: 処理対象 → SDR出力(ゲインマップなし)・hdrDropped
        let out = dir.appendingPathComponent("out.jpg")
        guard case .encoded(let r) = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .autoQuality, outputFormat: .jpeg))) else { Issue.record("unreachable"); return }
        #expect(r.hdrDropped)
        let o = CGImageSourceCreateWithURL(out as CFURL, nil)!
        #expect(!ImageIOCompressor.inspect(o).auxiliary.contains("hdrGainMap"))
        let info = try #require(MediaFileInfo.readPhoto(src, bytes: 1)), info2 = try #require(MediaFileInfo.readPhoto(out, bytes: 1))
        #expect(ComparisonReport.make(original: info, processed: info2, keepDate: true, keepLocation: true).hdr == .droppedToSDR)
        // 設定でHDR写真を対象外にできる
        var off = PhotoSettings(mode: .autoQuality, outputFormat: .jpeg); off.allowDroppingHDRGainMap = false
        #expect(throws: PipelineError.unsupported(.hdrPhoto)) {
            try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: dir.appendingPathComponent("x.jpg"), outputType: .jpeg, settings: off))
        }
    }

    /// 8bitグレーのゲインマップを補助データとして持つHEICを合成する。失敗したらfalse。
    static func makeGainMapHEIC(at url: URL) throws -> Bool {
        let tmp = url.deletingLastPathComponent().appendingPathComponent("base.heic")
        guard (try? TestSupport.makeJPEG(at: tmp, width: 256, height: 256, type: .heic)) != nil,
              let src = CGImageSourceCreateWithURL(tmp as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil) else { return false }
        let gw = 64, gh = 64
        let desc: [String: Any] = ["Width": gw, "Height": gh, "BytesPerRow": gw, "PixelFormat": 0x4c303038]   // 'L008'
        let meta = CGImageMetadataCreateMutable()
        CGImageMetadataSetTagWithPath(meta, nil, "HDRGainMap:HDRGainMapVersion" as CFString,
                                      CGImageMetadataTagCreate("http://ns.apple.com/pixeldatainfo/1.0/" as CFString, "HDRGainMap" as CFString,
                                                               "HDRGainMapVersion" as CFString, .string, "65536" as CFString)!)
        let info: [String: Any] = [kCGImageAuxiliaryDataInfoData as String: Data(repeating: 128, count: gw * gh) as CFData,
                                   kCGImageAuxiliaryDataInfoDataDescription as String: desc,
                                   kCGImageAuxiliaryDataInfoMetadata as String: meta]
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, info as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return false }
        let check = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return CGImageSourceCopyAuxiliaryDataInfoAtIndex(check, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
    }

    // MARK: メタデータ保持(タイムゾーン・カメラ・標高)

    @Test func timeZoneCameraAltitudePreservedWithoutInventing() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 1200, height: 800, gps: (35.6812, 139.7671), date: "2024:05:06 07:08:09",
                                 offset: "+09:00", camera: true, altitude: 42)
        let srcMD = try #require(ImageMetadata.read(url: src))
        let ov = MetadataOverrides(creationDate: srcMD.exifDate, location: CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671), altitude: 42)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                                              settings: PhotoSettings(mode: .convertOnly, outputFormat: .jpeg), overrides: ov))
        let outMD = try #require(ImageMetadata.read(url: out))
        #expect(outMD.timeZoneOffset == "+09:00")                                  // タイムゾーンを引き継ぐ
        #expect(outMD.exifDate == srcMD.exifDate)                                  // 同一時刻(元の文字列をそのまま)
        #expect(outMD.altitude == 42)
        #expect(outMD.cameraKeys == srcMD.cameraKeys && outMD.cameraKeys.count >= 6)  // make/model/lens/iso/shutter/aperture/focal
        var rep = PreservationReport()
        ImageMetadata.fileLevelPreservation(source: srcMD, output: outMD, keepDate: true, keepLocation: true, overrides: ov, into: &rep)
        #expect(rep.fileDate == .kept && rep.timeZone == .kept && rep.fileLocation == .kept && rep.altitude == .kept && rep.cameraInfo == .kept)

        // 元にオフセット/カメラ/GPSが無ければ新規付与しない
        let src2 = dir.appendingPathComponent("in2.jpg"), out2 = dir.appendingPathComponent("out2.jpg")
        try TestSupport.makeJPEG(at: src2, width: 800, height: 600, gps: nil, date: nil)
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src2, output: out2, outputType: .jpeg, settings: PhotoSettings(mode: .convertOnly, outputFormat: .jpeg)))
        let o2 = try #require(ImageMetadata.read(url: out2))
        #expect(o2.timeZoneOffset == nil && o2.altitude == nil && !o2.hasGPS && o2.exifDate == nil && o2.cameraKeys.isEmpty)
        var rep2 = PreservationReport()
        ImageMetadata.fileLevelPreservation(source: ImageMetadata.read(url: src2), output: o2, keepDate: true, keepLocation: true, overrides: .init(), into: &rep2)
        #expect(rep2.fileDate == .notPresent && rep2.timeZone == .notPresent && rep2.fileLocation == .notPresent && rep2.altitude == .notPresent && rep2.cameraInfo == .notPresent)
    }

    @Test func overrideDateKeepsSourceOffsetAndFormatsInThatZone() throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 600, height: 400, date: "2024:05:06 07:08:09", offset: "+09:00")
        // PHAssetで日時が編集されている場合はPHAsset優先。壁時計は元のオフセット(+09:00)で表現する。
        let edited = Date(timeIntervalSince1970: 1_700_000_000)    // 2023-11-14 22:13:20Z = 2023-11-15 07:13:20 JST
        _ = try ImageIOCompressor().encode(ImageEncodeRequest(input: src, output: out, outputType: .jpeg,
                                                              settings: PhotoSettings(mode: .convertOnly), overrides: MetadataOverrides(creationDate: edited)))
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(out as CFURL, nil)!, 0, nil) as! [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as! [CFString: Any]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2023:11:15 07:13:20")
        #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+09:00")
        #expect(ImageMetadata.read(url: out)?.exifDate == edited)
    }

    // MARK: 比較情報

    @Test func comparisonReportForPhotos() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in.jpg"), out = dir.appendingPathComponent("out.jpg")
        try TestSupport.makeJPEG(at: src, width: 2000, height: 3000, orientation: 6, gps: (35.0, 139.0))
        guard case .encoded = try ImageIOCompressor().encode(ImageEncodeRequest(
            input: src, output: out, outputType: .jpeg, settings: PhotoSettings(mode: .targetSize, outputFormat: .keepOriginal, targetBytes: 500_000),
            overrides: MetadataOverrides(creationDate: ImageMetadata.read(url: src)?.exifDate, location: CLLocationCoordinate2D(latitude: 35, longitude: 139)))) else { Issue.record("x"); return }
        let o = try #require(await MediaFileInfo.read(url: src, kind: .photo)), p = try #require(await MediaFileInfo.read(url: out, kind: .photo))
        #expect(o.formatName == "JPEG" && o.width == 3000 && o.height == 2000)        // 向き(6)を考慮した表示寸法
        let r = ComparisonReport.make(original: o, processed: p, keepDate: true, keepLocation: true)
        #expect(r.reductionPercent! > 50 && r.date == .kept && r.location == .kept && r.hdr == .none)
        #expect(ComparisonReport.make(original: o, processed: p, keepDate: true, keepLocation: false).location == .lost)   // OFFなのに残っていれば検出
    }
}
